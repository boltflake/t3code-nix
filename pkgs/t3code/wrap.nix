# Puts the caller's providers on PATH for an unwrapped t3code or t3. t3code
# finds its providers on PATH, so this is all the bundling it needs. At
# startup t3code puts the user's login-shell PATH ahead of this one, so
# providers the user installed themselves win and these fill the gaps (see
# the README).
#
# No providers are bundled by default; choose them by t3code's driver names
# (providers.nix; "claude" and our package names work too) or as packages:
#
#   t3code.override { providers = [ "codex" "claude" ]; }
#   t3code.override { providers = [ pkgs.codex "opencode" ]; }
#
# A name that isn't a provider is an error that suggests the nearest one.
#
# Runtimes for agents t3code installs from the ACP registry, off by default:
#
#   t3code.override { acpRuntimes = [ "nodejs" ]; }   # npm agents
#   t3code.override { acpRuntimes = [ "uv" ]; }       # uv agents (uv, python3)
#
# They go at the end of PATH, after the providers: the user's own Node or uv
# (from the login shell's PATH, which t3code puts first) always wins.
#
# xdg-utils (xdg-open, xdg-mime, xdg-settings) is always suffixed at the very
# end of PATH (after the login shell's PATH, bundled providers, and any
# acpRuntimes), so OAuth flows, T3 Connect, and opening links work on minimal
# Linux setups without shadowing the user's own PATH.
#
# The HTML-preview browser (chrome-headless-shell, unfree) is off by default;
# enable it to link it where t3code looks for it (preview-browser.sh):
#
#   t3code.override { withPreviewBrowser = true; }
#
# Leaving it off drops it from the closure; a link an earlier launch made
# stays.
#
# T3 Connect's relay client is nixpkgs' cloudflared, named by
# T3CODE_CLOUDFLARED_PATH (unless the user sets it to something; t3 takes an
# empty or blank one as unset, so the wrapper does too, for whitespace as
# the shell's locale reads [:space:]).
# t3 looks there before its own downloads in ~/.t3/tools/cloudflared and
# before PATH, so an older download (from upstream's install) is never used
# and none is made. It's on PATH too.
#
# T3 Code's usage data (product events and relay traces, upstream's
# docs/user/telemetry.md) is off by default: every program here starts with
# T3CODE_TELEMETRY_ENABLED=false when the variable is unset, empty or only
# whitespace (as the shell's locale reads [:space:]; T3 Code takes an empty
# one as unset, so usage data would stay on). Any other value is the user's
# and stays as it is. DO_NOT_TRACK is never set: it would reach every agent
# T3 Code starts. Opt in with:
#
#   t3code.override { telemetry = true; }
#
# which leaves T3CODE_TELEMETRY_ENABLED untouched.
#
# The desktop app's own server takes the first free port from 3773 up. To
# pin it (for a port opened in the firewall, the NixOS module's
# openFirewall):
#
#   t3code.override { port = 3780; }
#
# which starts the app with T3CODE_PORT set to it when the variable is
# unset, empty or only whitespace (as for telemetry); any other value is the
# user's and stays. The app takes it from its own environment and leaves it
# out of its server's, so its terminals and agents don't get it. Desktop
# app only: the CLI inside it (withCli) isn't given it. With the default
# (null), the wrappers are as without this.
#
# The CLI refuses `t3 update`, `t3 service install`, `t3 up` and plain
# `t3 connect` (lib/guard.nix); for upstream's own service on purpose (with
# the module's runtimeCompat):
#
#   t3.override { allowUpstreamService = true; }
#
# The desktop app's Electron (desktop.nix, lib/electron.nix) is set here too
# and passed on; null keeps the unwrapped app's own choice ("auto"):
#
#   t3code.override { electron = "bundled"; }
#
# The desktop app can carry the CLI too, wrapped the same way (providers,
# PATH) but as the CLI (its guards, its preview-browser mode, its shell
# completions), plus `t3code-desktop` on the latest channel: the layout of
# nixpkgs' t3code, which the overlay's top-level t3code has. It sets
# meta.priority = 6 so a standalone `t3` (default priority 5) wins bin/t3
# and its shell completions without a profile collision.
#
#   t3code.override { withCli = true; }
#
# That `t3` is the app's own server and CLI on the app's own Electron
# (desktop-cli.nix), so it adds no second runtime. Without the app's
# programs, as a package of its own (what the modules install beside the app
# and run as the server):
#
#   t3code.mkDesktopCli { }                              # bin/t3 and its completions
#   t3code.mkDesktopCli { allowUpstreamService = true; }
#
# Both take the standalone CLI instead when given one:
#
#   t3code.override { withCli = true; cliUnwrapped = t3-unwrapped; }
#
# Arguments nixpkgs' t3code takes (enableClaude, …) fail with a message
# naming `providers`; any other unknown argument fails too.
let
  # nixpkgs' t3code takes enable<Tool> flags; this one takes providers.
  unknownArgMessage =
    name: unknown:
    let
      nixpkgsStyle = builtins.filter (a: builtins.match "enable[A-Z].*" a != null) unknown;
      list = builtins.concatStringsSep ", ";
    in
    "${name} (t3code-nix) was given arguments it doesn't take: ${list unknown}."
    + (
      if nixpkgsStyle != [ ] then
        " ${list nixpkgsStyle}: arguments of nixpkgs' t3code. This one bundles agent providers by name, providers = [ \"claude\" \"codex\" … ], and puts no other developer tools (git, gh) on T3 Code's PATH; see the README, \"Agent providers\" (https://github.com/boltflake/t3code-nix#agent-providers)."
      else
        ""
    )
    + (
      if builtins.elem "updateCheck" unknown then
        " updateCheck: the desktop app's update notice was removed; drop the argument."
      else
        ""
    )
    + (
      if builtins.elem "excludeProviders" unknown then
        " excludeProviders: removed; list only the providers you want in providers = [ … ]."
      else
        ""
    );
  wrapper =
    {
      lib,
      symlinkJoin,
      makeWrapper,
      installShellFiles,
      runCommand,
      replaceVars,
      coreutils,
      cloudflared,
      xdg-utils,
      nodejs,
      uv,
      python3,
      unwrapped,
      # The desktop app's Electron, or null for the unwrapped app's own.
      electron ? null,
      # Every provider this t3code supports: driver name -> package.
      availableProviders,
      # Drivers this channel's t3code no longer has, driver -> why
      # (gone-providers.nix).
      goneProviders ? { },
      providers ? [ ],
      previewBrowser,
      withPreviewBrowser ? false,
      acpRuntimes ? [ ],
      guard,
      allowUpstreamService ? false,
      telemetry ? false,
      # The desktop app's port (T3CODE_PORT), or null for upstream's scan.
      port ? null,
      # The CLI inside the desktop app. cliUnwrapped: a standalone CLI to run
      # instead of the app's own; cliPreviewBrowser: null for the app's.
      withCli ? false,
      cliUnwrapped ? null,
      cliPreviewBrowser ? null,
    }:
    let
      appAllowsUpstreamService = allowUpstreamService;
      # The unwrapped app, with the Electron asked for (desktop only).
      app =
        if electron == null then
          unwrapped
        else if unwrapped ? passthru.electron then
          unwrapped.override { inherit electron; }
        else
          throw "t3code: electron applies to the desktop app only, not ${unwrapped.name}";
      helper = import ./select-providers.nix {
        inherit lib;
        available = availableProviders;
        gone = goneProviders;
      };
      selected = helper.select { inherit providers; };

      # The ACP registry's runners: npm (with node) for npm agents; uv with a
      # full python3 for uv agents (uv would otherwise download a Python that
      # can't start without nix-ld, and python3Minimal lacks ssl).
      runtimes = {
        nodejs = [ nodejs ];
        uv = [
          uv
          python3
        ];
      };
      runtimeNames = lib.unique (
        map (
          r:
          if !builtins.isString r then
            throw "t3code: acpRuntimes takes names (${lib.concatStringsSep ", " (builtins.attrNames runtimes)}), not packages"
          else if runtimes ? ${r} then
            r
          else
            throw (helper.unknownRuntime r (builtins.attrNames runtimes))
        ) acpRuntimes
      );
      runtimeFlags = [
        "--suffix"
        "PATH"
        ":"
        (lib.makeBinPath (lib.concatMap (r: runtimes.${r}) runtimeNames ++ [ xdg-utils ]))
      ];

      # t3code looks for Antigravity on PATH as `agy_acp_server.par` and treats
      # it as the newer CLI when the real file is named `agy`. This link lives
      # only on t3code's PATH, not in the antigravity package.
      shims = runCommand "t3code-provider-shims" { } (
        ''
          mkdir -p $out/bin
        ''
        + lib.concatMapStrings (
          p:
          lib.optionalString (lib.getName p == "antigravity") ''
            ln -s ${p}/bin/agy $out/bin/agy_acp_server.par
          ''
        ) selected
      );
      # The CLI takes --base-dir; the desktop app doesn't.
      cli = if lib.hasPrefix "t3-" app.name then "1" else "0";
      linkPreviewBrowser = replaceVars ./preview-browser.sh (
        lib.genAttrs [
          "mkdir"
          "ln"
          "mv"
          "rm"
        ] (c: "${coreutils}/bin/${c}")
      );
      guardFlags = lib.optional (cli == "1" && !allowUpstreamService) guard.refuseT3;
      browserFlagsFor =
        mode: browser:
        lib.optionals withPreviewBrowser [
          "--run"
          (lib.concatStringsSep " " [
            ". ${linkPreviewBrowser};"
            "t3codeLinkPreviewBrowser ${mode}"
            "${browser}/libexec/chrome-headless-shell"
            browser.platform
            browser.version
            ''"$@" || echo "warning: couldn't link T3 Code's preview browser" >&2''
          ])
        ];
      browserFlags = browserFlagsFor cli previewBrowser;
      pathFlag = lib.makeBinPath (
        selected
        ++ [
          shims
          cloudflared
        ]
      );
      cloudflaredRun = ''case "''${T3CODE_CLOUDFLARED_PATH-}" in *[![:space:]]*) ;; *) export T3CODE_CLOUDFLARED_PATH=${cloudflared}/bin/cloudflared ;; esac'';
      telemetryRun = ''case "''${T3CODE_TELEMETRY_ENABLED-}" in *[![:space:]]*) ;; *) export T3CODE_TELEMETRY_ENABLED=false ;; esac'';
      # After cloudflaredRun on the same line, adding the --run line unless
      # usage data is opted into (telemetry = true).
      telemetryFlags =
        if !builtins.isBool telemetry then
          throw "t3code: telemetry takes true or false, not ${builtins.typeOf telemetry}"
        else
          lib.optionalString (!telemetry) " --run ${lib.escapeShellArg telemetryRun}";
      # The desktop app's programs only, after telemetryFlags on the same line,
      # so that with the default (null) the build script is unchanged.
      portRun =
        if port == null then
          null
        else if !builtins.isInt port || port < 1 || port > 65535 then
          throw "t3code: port takes a TCP port number (1 to 65535) or null, not ${
            if builtins.isInt port then toString port else builtins.typeOf port
          }"
        else if cli == "1" then
          throw "t3code: port applies to the desktop app only, not ${app.name} (the CLI takes T3CODE_PORT or --port itself)"
        else
          ''case "''${T3CODE_PORT-}" in *[![:space:]]*) ;; *) export T3CODE_PORT=${toString port} ;; esac'';
      portFlags = lib.optionalString (portRun != null) " --run ${lib.escapeShellArg portRun}";

      # The desktop app's CLI: what it runs, and its program and completions,
      # for an app with `withCli` and for mkDesktopCli alike. No portFlags:
      # `t3 serve` would take the app's port as its own.
      desktopCli = import ./desktop-cli.nix { inherit app cliUnwrapped; };
      effectiveCliPreviewBrowser =
        if cliPreviewBrowser != null then cliPreviewBrowser else previewBrowser;
      installDesktopCli =
        if cli == "1" then
          throw "t3code: withCli applies to the desktop app only, not ${app.name}"
        else
          allowed:
          ''
            makeWrapper ${desktopCli.program} "$out/bin/t3" \
              ${lib.concatStringsSep " " (lib.optional (!allowed) guard.refuseT3)} \
              --prefix PATH : ${pathFlag} \
              ${lib.escapeShellArgs runtimeFlags} \
              --run ${lib.escapeShellArg cloudflaredRun}${telemetryFlags} \
              ${lib.escapeShellArgs (browserFlagsFor "1" effectiveCliPreviewBrowser ++ desktopCli.flags)}
          ''
          + completions desktopCli.command;
      mkDesktopCli =
        {
          allowUpstreamService ? appAllowsUpstreamService,
        }:
        let
          pname = "t3${lib.removePrefix "t3code" app.meta.mainProgram}";
          version = lib.getVersion desktopCli.unwrapped;
        in
        runCommand "${pname}-${version}"
          {
            inherit pname version;
            allowSubstitutes = true;
            preferLocalBuild = false;
            nativeBuildInputs = [
              makeWrapper
              installShellFiles
            ];
            passthru = {
              inherit (desktopCli)
                unwrapped
                electronExe
                serverEntry
                resourceMonitorRun
                ;
              providers = selected;
              inherit availableProviders;
              acpRuntimes = runtimeNames;
              previewBrowser = if withPreviewBrowser then effectiveCliPreviewBrowser else null;
              inherit telemetry telemetryRun linkPreviewBrowser;
              # The CLI takes T3CODE_PORT or --port itself.
              port = null;
            };
            meta = {
              inherit (app.meta)
                homepage
                license
                sourceProvenance
                platforms
                ;
              description = "T3 Code's headless CLI and server (t3), on the desktop app's runtime";
              mainProgram = "t3";
            };
          }
          ''
            mkdir -p $out/bin
            ${installDesktopCli allowUpstreamService}
          '';
      completions = bin: ''
        export HOME=$(mktemp -d)
        export T3CODE_HOME=$HOME/.t3
        for shell in bash zsh fish; do
          ${bin} --completions $shell > $HOME/t3.$shell
        done
        installShellCompletion --bash --name t3 $HOME/t3.bash
        installShellCompletion --cmd t3 --zsh $HOME/t3.zsh --fish $HOME/t3.fish
      '';
    in
    symlinkJoin {
      name = lib.replaceStrings [ "-unwrapped" ] [ "" ] app.name;
      paths = [ app ] ++ lib.optional (withCli && cliUnwrapped != null) cliUnwrapped;
      # symlinkJoin defaults to allowSubstitutes = false, which would force Nix
      # to fetch build tools and rebuild the cached default wrappers locally.
      allowSubstitutes = true;
      preferLocalBuild = false;
      nativeBuildInputs = [
        makeWrapper
      ]
      ++ lib.optional (cli == "1" || withCli) installShellFiles;

      postBuild = ''
        for bin in ${app}/bin/*; do
          name=$(basename "$bin")
          rm "$out/bin/$name"
          makeWrapper "$bin" "$out/bin/$name" \
            ${lib.concatStringsSep " " guardFlags} \
            --prefix PATH : ${pathFlag} \
            ${lib.escapeShellArgs runtimeFlags} \
            --run ${lib.escapeShellArg cloudflaredRun}${telemetryFlags}${portFlags} \
            ${lib.escapeShellArgs browserFlags}
        done
      ''
      # The CLI's shell completions, from the (already patched) binary itself,
      # with a throwaway home: they complete the command `t3`.
      + lib.optionalString (cli == "1") (completions "${app}/bin/t3")
      # The CLI inside the desktop app, wrapped as the CLI is.
      + lib.optionalString withCli (
        ''
          rm -f "$out/bin/t3"
        ''
        + installDesktopCli allowUpstreamService
        # nixpkgs' name for the desktop app, on the channel nixpkgs has.
        + lib.optionalString (app.meta.mainProgram or null == "t3code") ''
          ln -s t3code $out/bin/t3code-desktop
        ''
      );

      passthru = {
        unwrapped = app;
        electron = app.passthru.electron or null;
        providers = selected;
        # Every provider this t3code supports (the smoke test's and the
        # doctor's list).
        inherit availableProviders;
        acpRuntimes = runtimeNames;
        previewBrowser = if withPreviewBrowser then previewBrowser else null;
        cliPreviewBrowser = if withCli && withPreviewBrowser then effectiveCliPreviewBrowser else null;
        inherit withCli unknownArgMessage;
        # Whether usage data is left on (false: turned off), and the line that
        # turns it off (for the telemetry-wrapper check).
        inherit telemetry telemetryRun;
        # The desktop app's pinned port (null: upstream's scan), and the line
        # that sets it (for the port-wrapper check).
        inherit port portRun;
        # For the preview-browser-link check.
        inherit linkPreviewBrowser;
      }
      # The desktop app's CLI as a package of its own, built when asked for;
      # the CLI wrapper has none.
      // lib.optionalAttrs (cli == "0") {
        inherit mkDesktopCli;
      };

      meta =
        app.meta
        // {
          description =
            if selected != [ ] then
              lib.replaceStrings [ "without providers" ] [ "with its providers" ] app.meta.description
            else
              app.meta.description;
        }
        // lib.optionalAttrs withCli { priority = 6; };
    };

  known = builtins.functionArgs wrapper;
in
# lib.setFunctionArgs, which needs no lib: callPackage fills `known`, and an
# override with an argument outside it gets the message, not Nix's own error.
{
  __functionArgs = known;
  __functor =
    _: args:
    let
      unknown = builtins.attrNames (removeAttrs args (builtins.attrNames known));
    in
    if unknown == [ ] then
      wrapper args
    else
      throw (
        unknownArgMessage (builtins.replaceStrings [ "-unwrapped" ] [ "" ]
          (builtins.parseDrvName (args.unwrapped.name or "t3code")).name
        ) unknown
      );
}
